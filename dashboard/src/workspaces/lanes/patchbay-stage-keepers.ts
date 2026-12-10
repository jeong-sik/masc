/**
 * The Keepers on a card of the Lanes stages: a group's members, a Keeper
 * card's name as a button, and the status card of the Keeper that is open.
 *
 * The member chips and the status card are the shelf's own. Which card is
 * open is the rack's to say, so the shelf and the stages show the same one.
 */

import { html } from '../../lib/html'
import type { PatchbayGroup, PatchbayGroupMember } from './patchbay-model'
import {
  KeeperNowCard,
  keeperCardFacts,
  type InboundCables,
  type KeeperNowIndex,
} from './patchbay-keeper-card'
import { KeeperChip, keeperChipTitle, keeperDot, KeeperProgressTag, type TurnsObservation } from './patchbay-keeper-progress'

/** Who the Keepers on the stages are, as the rack lists them. The maps are
 *  keyed by module address, the way the rack keys its own cards, so the
 *  stages build no address. The open card is the rack's: the shelf and the
 *  stages show the same Keeper's card. */
export interface StageRoster {
  /** The group behind each group card. */
  readonly groups: ReadonlyMap<string, PatchbayGroup>
  /** The group and member behind each Keeper card. A Keeper in no group is
   *  not here: the rack knows no turn status for it. */
  readonly keepers: ReadonlyMap<string, SeatedKeeper>
  readonly keeperNow: KeeperNowIndex | null | undefined
  /** When the list last read the Keepers' turns, for the time a running turn shows. */
  readonly turnsObservation: TurnsObservation | null
  /** The key of the member whose card is open. */
  readonly openKeeperKey: string | null
  readonly onToggleKeeper: (key: string) => void
  /** The cables of the patch on the rack that end at a group, by the group's address. */
  readonly inboundFor: (groupAddress: string) => InboundCables
  readonly groupAddressOf: (group: PatchbayGroup) => string
  /** The rack's key of a member's status card: what `openKeeperKey` holds. */
  readonly memberKeyOf: (group: PatchbayGroup, member: PatchbayGroupMember) => string
  readonly onOpenLane?: (laneId: string) => void
}

/** A Keeper and the group it is a member of. */
export interface SeatedKeeper {
  readonly group: PatchbayGroup
  readonly member: PatchbayGroupMember
}

/** Whether the Keeper whose status card is open has a card of its own among
 *  the cards at `addresses`. */
export function openOnOwnCard(roster: StageRoster, addresses: readonly string[]): boolean {
  return addresses.some((address) => {
    const seated = roster.keepers.get(address)
    return seated !== undefined && roster.memberKeyOf(seated.group, seated.member) === roster.openKeeperKey
  })
}

/** The member whose status card is open under a card: the Keeper itself on
 *  its own card, or one of a group's who has no card of its own. The status
 *  card is shown in one place. */
export function openMemberOn(
  roster: StageRoster,
  group: PatchbayGroup | null,
  seated: SeatedKeeper | null,
  ownCardOpen: boolean,
): SeatedKeeper | null {
  if (seated !== null) {
    return roster.memberKeyOf(seated.group, seated.member) === roster.openKeeperKey ? seated : null
  }
  if (group === null || ownCardOpen) return null
  const member = group.members.find((m) => roster.memberKeyOf(group, m) === roster.openKeeperKey)
  return member === undefined ? null : { group, member }
}

/** A Keeper card's name, pressed to open the Keeper's status card. */
export function StageKeeperTitle(props: {
  readonly roster: StageRoster
  readonly seated: SeatedKeeper
  readonly open: boolean
  readonly address: string
  readonly title: string
}) {
  const { roster, seated } = props
  const facts = keeperCardFacts(seated.member.name, roster.keeperNow)
  const dot = keeperDot(facts, seated.member.status)
  return html`
    <button
      type="button"
      className="pb-stage-title-btn"
      data-testid=${`pb-stage-keeper-${props.address}`}
      data-status=${dot}
      aria-expanded=${props.open}
      title=${keeperChipTitle(seated.member.name, facts, dot)}
      onClick=${() => roster.onToggleKeeper(roster.memberKeyOf(seated.group, seated.member))}
    >
      <span className="pb-dot" data-state=${dot === 'unknown' ? undefined : dot} aria-hidden="true"></span>
      ${props.title}
      <${KeeperProgressTag} facts=${facts} observation=${roster.turnsObservation} />
    </button>
  `
}

/** A group card's members, each pressed to open its status card. */
export function StageCardMembers(props: {
  readonly roster: StageRoster
  readonly group: PatchbayGroup
  readonly title: string
}) {
  const { roster, group } = props
  return html`
    <div className="pb-stage-members" aria-label=${`${props.title} 구성원`}>
      ${group.members.length === 0
        ? html`<span className="pb-empty-note">배정된 Keeper 없음</span>`
        : group.members.map((member) => {
            const key = roster.memberKeyOf(group, member)
            return html`
              <${KeeperChip}
                key=${member.name}
                name=${member.name}
                testId=${`pb-stage-member-${key}`}
                facts=${keeperCardFacts(member.name, roster.keeperNow)}
                turn=${member.status}
                observation=${roster.turnsObservation}
                expanded=${roster.openKeeperKey === key}
                onClick=${() => roster.onToggleKeeper(key)}
              />
            `
          })}
    </div>
  `
}

/** The status card of the Keeper that is open under a card. */
export function StageCardKeeper(props: { readonly roster: StageRoster; readonly open: SeatedKeeper }) {
  const { roster, open } = props
  const key = roster.memberKeyOf(open.group, open.member)
  return html`
    <div className="pb-stage-keeper">
      <${KeeperNowCard}
        name=${open.member.name}
        facts=${keeperCardFacts(open.member.name, roster.keeperNow)}
        turn=${open.member.status}
        inboundTo="group"
        inbound=${roster.inboundFor(roster.groupAddressOf(open.group))}
        onOpenLane=${roster.onOpenLane}
        onClose=${() => roster.onToggleKeeper(key)}
      />
    </div>
  `
}
