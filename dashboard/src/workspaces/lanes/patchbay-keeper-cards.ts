/** The Keeper status card of the rack: which chips can open it, and what it is told of each Keeper. */

import { useCallback, useEffect, useId, useRef, useState } from 'react'
import type { KeeperTurnsObservation } from '../keepers/turn-elapsed'
import { splitInJack } from '../../lib/patchbay-address'
import { wakeModeText, type InboundCables, type KeeperNowIndex } from './patchbay-keeper-card'
import {
  cableDelivery,
  describeCableFlow,
  formatCableRecordKo,
  type PatchbayCable,
  type PatchbayGroup,
  type PatchbayPatch,
  type PatchbayUtility,
} from '../../patchbay/patchbay-model'
import { directCardKey, groupKey, keeperKey, keepersWiredBy, memberCardKey } from './patchbay-rack-helpers'
import type { RackView } from './patchbay-rack-scope'
import type { ShelfKeeper, ShelfModules } from './patchbay-shelf-modules'
import type { SeatedKeeper, StageRoster } from './patchbay-stage-keepers'
import type { SeatOccupant } from './patchbay-stage-reseat'

/** The one Keeper status card the rack opens, and what the list says of each Keeper. */
export interface KeeperCards {
  readonly cardId: string
  /** The key of the Keeper whose card is open. */
  readonly openKey: string | null
  readonly keeperNow: KeeperNowIndex | null | undefined
  readonly turnsObservation: KeeperTurnsObservation | null
  /** The cables of the patch on the rack that wake a module: a member's group, or a Keeper in no group. */
  readonly inboundFor: (moduleKey: string) => InboundCables
  readonly onToggle: (key: string) => void
  readonly onClose: () => void
}

/** The keys of the status cards whose chips are on the screen. */
function keeperCardKeys(
  groups: readonly PatchbayGroup[],
  directNames: readonly string[],
): ReadonlySet<string> {
  return new Set([
    ...groups.flatMap((g) => g.members.map((m) => memberCardKey(g.id, m.name))),
    ...directNames.map(directCardKey),
  ])
}

/** The Keepers the shelf gives a chip: the ones its card draws and a cable names. */
function wiredKeeperNames(keepers: readonly ShelfKeeper[]): readonly string[] {
  return keepers.filter((k) => k.wired).map((k) => k.name)
}

/** The Keepers in no group that a cable of the patch names. */
function directKeeperNames(groups: readonly PatchbayGroup[], cables: readonly PatchbayCable[]): readonly string[] {
  const members = new Set(groups.flatMap((g) => g.members.map((m) => m.name)))
  return keepersWiredBy(cables).filter((name) => !members.has(name))
}

/** The cables that wake `moduleKey`. Connector turns and replies bypass the inbox, so they are left out. */
export function inboundCablesTo(moduleKey: string, patch: {
  readonly draft: PatchbayPatch | null
  readonly cables: readonly PatchbayCable[]
  readonly groupNameById: ReadonlyMap<string, string>
  readonly utilById: ReadonlyMap<string, PatchbayUtility>
  readonly nowSec: number
}): InboundCables {
  if (patch.draft === null) return { kind: 'no_patch' }
  return {
    kind: 'patch',
    enabled: patch.draft.enabled,
    lines: patch.cables
      .filter((c) => splitInJack(c.toJack)?.module === moduleKey && cableDelivery(c)?.kind === 'keeper')
      .map((c) => ({
        id: c.id,
        flowText: describeCableFlow(c, patch.groupNameById, patch.utilById),
        wakeText: wakeModeText(c.wake),
        activityText: formatCableRecordKo(c, patch.nowSec),
      })),
  }
}

/** Who the Keepers on the stages are, by the address of their cards. */
export function stageRosterOf(
  groups: readonly PatchbayGroup[],
  cables: readonly PatchbayCable[],
  cards: KeeperCards,
): StageRoster {
  return {
    groups: new Map(groups.map((g) => [groupKey(g.id), g])),
    // A member's own card is its member's; a Keeper in no group is seated by the name its cables call.
    keepers: new Map<string, SeatedKeeper>([
      ...keepersWiredBy(cables).map((name) => {
        const address = keeperKey(name)
        return [address, { kind: 'direct', name, address }] as const
      }),
      ...groups.flatMap((g) =>
        g.members.map((m) => [keeperKey(m.name), { kind: 'member', group: g, member: m }] as const),
      ),
    ]),
    keeperNow: cards.keeperNow,
    turnsObservation: cards.turnsObservation,
    openKeeperKey: cards.openKey,
    keeperCardId: cards.cardId,
    onToggleKeeper: cards.onToggle,
    inboundFor: cards.inboundFor,
    groupAddressOf: (group) => groupKey(group.id),
    memberKeyOf: (group, member) => memberCardKey(group.id, member.name),
    directKeyOf: directCardKey,
  }
}

/** Who can take a seat on the stages: the Keepers the server has a profile for, and the groups, under the names
 *  their cards carry. Undefined while the snapshot does not say which Keepers there are: no card is then called
 *  an empty seat. */
export function seatOccupantsOf(
  groups: readonly PatchbayGroup[],
  keepersWithProfile: ReadonlySet<string> | null,
  groupNameById: ReadonlyMap<string, string>,
): readonly SeatOccupant[] | undefined {
  if (keepersWithProfile === null) return undefined
  const groupLabel = (group: PatchbayGroup): string => {
    const name = groupNameById.get(group.id) ?? group.id
    // Two groups of one name are told apart by their ids.
    return groups.some((other) => other.id !== group.id && groupNameById.get(other.id) === name) ? `${name} (${group.id})` : name
  }
  return [
    ...[...keepersWithProfile].map((name) => ({ address: keeperKey(name), label: name, kind: 'keeper' as const })),
    ...groups.map((g) => ({ address: groupKey(g.id), label: groupLabel(g), kind: 'group' as const })),
  ]
}

/** The Keeper cards the view on the screen has a chip for. The stages read their own layout, so there every group's
 *  members and every Keeper a cable names count (a member's own card there is its member's). The flowchart has none. */
export function drawnKeeperCards(
  view: RackView,
  groups: readonly PatchbayGroup[],
  cables: readonly PatchbayCable[],
  shelf: Pick<ShelfModules, 'groups' | 'keepers'>,
): ReadonlySet<string> {
  switch (view) {
    case 'stage':
      return keeperCardKeys(groups, directKeeperNames(groups, cables))
    case 'shelf':
      return keeperCardKeys(shelf.groups, wiredKeeperNames(shelf.keepers))
    case 'diagram':
      return keeperCardKeys([], [])
  }
}

export interface OpenKeeperCard {
  readonly cardId: string
  readonly openKey: string | null
  readonly toggle: (key: string) => void
  /** Stable. */
  readonly close: () => void
  /** Closes the card while the rack renders if its chip is not among `drawn`: a refresh, a preview, a hidden
   *  module, the category or the view took it. The card does not come back unseen, and Esc has no unseen state. */
  readonly keepOnly: (drawn: ReadonlySet<string>) => void
}

/** Both rack views show at most one Keeper status card. */
export function useOpenKeeperCard(): OpenKeeperCard {
  const cardId = useId()
  const [openKey, setOpenKey] = useState<string | null>(null)
  return {
    cardId,
    openKey,
    toggle: (key) => setOpenKey((open) => (open === key ? null : key)),
    close: useCallback(() => setOpenKey(null), []),
    keepOnly: (drawn) => {
      if (openKey !== null && !drawn.has(openKey)) setOpenKey(null)
    },
  }
}

/** Moves the focus to the title of the Keepers' card once it is drawn: a Keeper just made replaces the slot whose
 *  button had the focus, after the rack reads it. */
export function useKeepersTitleFocus(drawsKeepers: boolean) {
  const [wanted, setWanted] = useState(false)
  const titleRef = useRef<HTMLHeadingElement>(null)
  useEffect(() => {
    if (!wanted || !drawsKeepers) return
    titleRef.current?.focus()
    setWanted(false)
  }, [wanted, drawsKeepers])
  return { titleRef, request: () => setWanted(true) }
}
