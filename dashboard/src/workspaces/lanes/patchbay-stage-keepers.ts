/**
 * The Keepers on a card of the Lanes stages: a group's members, a Keeper
 * card's name as a button, and the status card of the Keeper that is open.
 *
 * The member chips and the status card are the shelf's own. Which card is
 * open is the rack's to say, so the shelf and the stages show the same one.
 */

import { html } from '../../lib/html'
import type { PatchbayGroup, PatchbayGroupMember } from '../../patchbay/patchbay-model'
import {
  KeeperNowCard,
  keeperCardFacts,
  type InboundCables,
  type KeeperNowIndex,
} from './patchbay-keeper-card'
import type { KeeperTurnsObservation } from '../keepers/turn-elapsed'
import { KeeperChip, keeperChipTitle, keeperDisclosureProps, keeperDot, KeeperProgressTag } from './patchbay-keeper-progress'
import type { PatchbayMemberStatus } from '../../patchbay/patchbay-model'

/** Who the Keepers on the stages are, as the rack lists them. The maps are
 *  keyed by module address, the way the rack keys its own cards, so the
 *  stages build no address. The open card is the rack's: the shelf and the
 *  stages show the same Keeper's card. */
export interface StageRoster {
  /** The group behind each group card. */
  readonly groups: ReadonlyMap<string, PatchbayGroup>
  /** Who is behind each Keeper card: a group's member, or a Keeper in no
   *  group that a cable names by its own name. */
  readonly keepers: ReadonlyMap<string, SeatedKeeper>
  readonly keeperNow: KeeperNowIndex | null | undefined
  /** When the list last read the Keepers' turns, for the time a running turn shows. */
  readonly turnsObservation: KeeperTurnsObservation | null
  /** The key of the Keeper whose card is open: a member's or a Keeper's in no group. */
  readonly openKeeperKey: string | null
  readonly keeperCardId: string
  readonly onToggleKeeper: (key: string) => void
  /** The cables of the patch on the rack that end at a module, by the module's address: a member's
   *  group, or a Keeper in no group. */
  readonly inboundFor: (moduleAddress: string) => InboundCables
  readonly groupAddressOf: (group: PatchbayGroup) => string
  /** The rack's key of a member's status card: what `openKeeperKey` holds. */
  readonly memberKeyOf: (group: PatchbayGroup, member: PatchbayGroupMember) => string
  /** The rack's key of the status card of a Keeper in no group. */
  readonly directKeyOf: (name: string) => string
}

/** A Keeper on a Keeper card: a member of a group, or a Keeper in no group with the address of its card. */
export type SeatedKeeper =
  | { readonly kind: 'member'; readonly group: PatchbayGroup; readonly member: PatchbayGroupMember }
  | { readonly kind: 'direct'; readonly name: string; readonly address: string }

function seatedName(seated: SeatedKeeper): string {
  return seated.kind === 'member' ? seated.member.name : seated.name
}

/** The patchbay's read of the model turn: a member has one, a Keeper in no group none. */
function seatedTurn(seated: SeatedKeeper): PatchbayMemberStatus | null {
  return seated.kind === 'member' ? seated.member.status : null
}

function seatedKey(roster: StageRoster, seated: SeatedKeeper): string {
  return seated.kind === 'member' ? roster.memberKeyOf(seated.group, seated.member) : roster.directKeyOf(seated.name)
}

/** Whether the Keeper whose status card is open has a card of its own among
 *  the cards at `addresses`. */
export function openOnOwnCard(roster: StageRoster, addresses: readonly string[]): boolean {
  return addresses.some((address) => {
    const seated = roster.keepers.get(address)
    return seated !== undefined && seatedKey(roster, seated) === roster.openKeeperKey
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
    return seatedKey(roster, seated) === roster.openKeeperKey ? seated : null
  }
  if (group === null || ownCardOpen) return null
  const member = group.members.find((m) => roster.memberKeyOf(group, m) === roster.openKeeperKey)
  return member === undefined ? null : { kind: 'member', group, member }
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
  const name = seatedName(seated)
  const facts = keeperCardFacts(name, roster.keeperNow)
  const dot = keeperDot(facts, seatedTurn(seated))
  const testId = `pb-stage-keeper-${props.address}`
  const title = keeperChipTitle(name, facts, seatedTurn(seated))
  return html`
    <button
      type="button"
      className="pb-stage-title-btn"
      data-testid=${testId}
      data-status=${dot}
      ...${keeperDisclosureProps(roster.keeperCardId, props.open, () => roster.onToggleKeeper(seatedKey(roster, seated)))}
      aria-label=${title}
      title=${title}
    >
      <span className="pb-dot" data-state=${dot === 'unknown' ? undefined : dot} aria-hidden="true"></span>
      ${props.title}
      <${KeeperProgressTag} facts=${facts} observation=${roster.turnsObservation} testId=${`${testId}-progress`} />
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
                keeperCardId=${roster.keeperCardId}
                key=${member.name}
                name=${member.name}
                testId=${`pb-stage-member-${key}`}
                facts=${keeperCardFacts(member.name, roster.keeperNow)}
                turn=${member.status}
                observation=${roster.turnsObservation}
                expanded=${roster.openKeeperKey === key}
                onClick=${() => roster.onToggleKeeper(key)}
                describedBy=${null}
              />
            `
          })}
    </div>
  `
}

/** The status card of the Keeper that is open under a card. */
export function StageCardKeeper(props: { readonly roster: StageRoster; readonly open: SeatedKeeper }) {
  const { roster, open } = props
  const name = seatedName(open)
  return html`
    <div className="pb-stage-keeper">
      <${KeeperNowCard}
        id=${roster.keeperCardId}
        name=${name}
        facts=${keeperCardFacts(name, roster.keeperNow)}
        turn=${seatedTurn(open)}
        inboundTo=${open.kind === 'member' ? 'group' : 'keeper'}
        inbound=${roster.inboundFor(open.kind === 'member' ? roster.groupAddressOf(open.group) : open.address)}
        onClose=${() => roster.onToggleKeeper(seatedKey(roster, open))}
      />
    </div>
  `
}
