/** The cards on the bottom shelf that receive signals: Keeper groups, and the Keepers a cable can call by name. */

import type { MouseEvent as ReactMouseEvent, Ref, SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { PatchbayGroupChecks } from './patchbay-group-checks'
import {
  qualificationNote,
  qualificationRank,
  type MemberQualification,
} from './patchbay-group-qualification'
import {
  bayInPort,
  bayOutPort,
  foldButton,
  foldPorts,
  JackBay,
  type RackJacks,
  type StripLook,
} from './patchbay-jack-bay'
import { KeeperNowCard, keeperCardFacts } from './patchbay-keeper-card'
import type { KeeperCards } from './patchbay-keeper-cards'
import { KeeperChip } from './patchbay-keeper-progress'
import {
  parseInJack,
  shortPortLabel,
  type PatchbayCable,
  type PatchbayGroup,
  type PatchbayMemberStatus,
} from '../../patchbay/patchbay-model'
import type { ModuleSummaryInput, SummaryTriggerProps } from './patchbay-module-summary'
import {
  CHECK_OUT_PORTS,
  CONNECTOR_OUT_PORTS,
  directCardKey,
  extractQuorumPorts,
  formatSlugTitle,
  GROUP_DEFAULT_OUT_PORTS,
  groupKey,
  KEEPER_DEFAULT_OUT_PORTS,
  KEEPER_WITHOUT_PROFILE_NOTE,
  KEEPERS_CARD_TITLE,
  keeperKey,
  memberCardKey,
  mergeUnique,
  OPERATOR_OUT_PORTS,
  wiredOutPortsFor,
  type BayPort,
} from './patchbay-rack-helpers'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import type { ShelfKeeper } from './patchbay-shelf-modules'

function keeperChip(cards: KeeperCards, chip: {
  readonly name: string
  readonly cardKey: string
  readonly testId: string
  readonly turn: PatchbayMemberStatus | null
  readonly describedBy: string | null
}) {
  return html`
    <${KeeperChip}
      keeperCardId=${cards.cardId}
      key=${chip.name}
      name=${chip.name}
      testId=${chip.testId}
      facts=${keeperCardFacts(chip.name, cards.keeperNow)}
      turn=${chip.turn}
      observation=${cards.turnsObservation}
      expanded=${cards.openKey === chip.cardKey}
      onClick=${(e: ReactMouseEvent<HTMLButtonElement>) => {
        // A press on a chip is not a press on empty rack, which would drop a cable in hand and the selection.
        e.stopPropagation()
        cards.onToggle(chip.cardKey)
      }}
      describedBy=${chip.describedBy}
    />
  `
}

function openKeeperCard(cards: KeeperCards, open: {
  readonly name: string
  readonly turn: PatchbayMemberStatus | null
  readonly inboundTo: 'group' | 'keeper'
  readonly moduleKey: string
}) {
  return html`
    <${KeeperNowCard}
      id=${cards.cardId}
      name=${open.name}
      facts=${keeperCardFacts(open.name, cards.keeperNow)}
      turn=${open.turn}
      inboundTo=${open.inboundTo}
      inbound=${cards.inboundFor(open.moduleKey)}
      onClose=${cards.onClose}
    />
  `
}

/** What a group card says and which jacks it has, before any is folded. */
export interface GroupCard {
  readonly key: string
  readonly title: string
  /** What the group is for, in one line; empty when no one says. */
  readonly duty: string
  readonly inPorts: readonly BayPort[]
  readonly outPorts: readonly BayPort[]
}

/** `role` is the part a preset or a walkthrough gives the group. `quorum` is how many members its 합동 jack asks for. */
export function groupCard(
  group: PatchbayGroup,
  role: string | undefined,
  quorum: number,
  cables: readonly PatchbayCable[],
  wired: ReadonlySet<string>,
): GroupCard {
  const key = groupKey(group.id)
  const offeredOut = group.checks.length > 0 ? [...GROUP_DEFAULT_OUT_PORTS, ...CHECK_OUT_PORTS] : GROUP_DEFAULT_OUT_PORTS
  return {
    key,
    title: group.name || formatSlugTitle(group.id),
    duty: role || group.description || '',
    inPorts: [
      ...(['dispatch_one', 'route_owner', 'broadcast'] as const)
        .map((port) => bayInPort(wired, key, port, shortPortLabel(port), 'orange')),
      ...extractQuorumPorts(group.id, cables, quorum)
        .map((k) => bayInPort(wired, key, `quorum:${k}`, `${k}명 합동`, 'blue')),
    ],
    outPorts: mergeUnique(offeredOut, wiredOutPortsFor(key, cables))
      .map((port) => bayOutPort(wired, key, port, shortPortLabel(port), 'orange')),
  }
}

export function groupSummary(group: PatchbayGroup, card: GroupCard): ModuleSummaryInput {
  return {
    kicker: '그룹',
    title: card.title,
    description: card.duty === '' ? null : card.duty,
    outPorts: card.outPorts,
    inPorts: card.inPorts,
    outJacks: group.outJacks,
  }
}

/** A Keeper an admin can put in the group, or take out of it (`groupId` null). */
interface SeatMove {
  readonly key: string
  readonly keeperName: string
  readonly groupId: string | null
  /** Why the Keeper cannot be moved; null when it can. */
  readonly blocked: string | null
  readonly label: string
}

export interface GroupSeats {
  readonly joins: readonly SeatMove[]
  readonly leaves: readonly SeatMove[]
}

/** Keepers that hold every service the group names come first; the others say what they lack. The operator
 *  still picks any of them. */
export function groupSeats(
  group: PatchbayGroup,
  groupByKeeper: ReadonlyMap<string, PatchbayGroup>,
  keeperNames: readonly string[],
  canJoinGroup: (name: string) => boolean,
  qualificationOf: (required: readonly string[], name: string) => MemberQualification,
): GroupSeats {
  const joins = keeperNames
    .filter((name) => groupByKeeper.get(name)?.id !== group.id)
    .map((name) => ({ name, qualification: qualificationOf(group.requiredIdentities, name) }))
    .sort((a, b) => qualificationRank(a.qualification) - qualificationRank(b.qualification))
    .map(({ name, qualification }): SeatMove => {
      const from = groupByKeeper.get(name)
      const blocked = canJoinGroup(name) ? null : KEEPER_WITHOUT_PROFILE_NOTE
      const note = qualificationNote(qualification)
      const seated = from !== undefined
        ? `${name} (지금 ${from.name || formatSlugTitle(from.id)})`
        : name
      return {
        key: `join:${name}`,
        keeperName: name,
        groupId: group.id,
        blocked,
        label: blocked !== null
          ? `${name} · ${blocked}`
          : note !== null
            ? `${seated} · ${note}`
            : seated,
      }
    })
  const leaves = group.members.map((m): SeatMove => ({
    key: `leave:${m.name}`,
    keeperName: m.name,
    groupId: null,
    blocked: null,
    label: m.name,
  }))
  return { joins, leaves }
}

export interface GroupStripProps {
  readonly group: PatchbayGroup
  readonly card: GroupCard
  readonly look: StripLook
  readonly jacks: RackJacks
  /** A signal has just reached the group. */
  readonly pulsed: boolean
  readonly keeperCards: KeeperCards
  readonly qualificationOf: (required: readonly string[], name: string) => MemberQualification
  readonly nowSec: number
  readonly saving: boolean
  /** Who can be moved in and out; null when the reader cannot move anyone. */
  readonly seats: GroupSeats | null
  readonly onMoveKeeper: (keeperName: string, groupId: string | null) => void
  /** Null when the group cannot be deleted here. */
  readonly onDelete: (() => void) | null
  /** Stops a check run; null when the reader cannot. */
  readonly cancelCheckRun: NonNullable<PatchbayTransport['cancelCheckRun']> | null
  readonly goalTitleById: ReadonlyMap<string, string>
  readonly focusedGoalId: string | null
  readonly onToggleGoal: (goalId: string) => void
  /** How many members the 합동 jack asks for, and a change of it by one; null while the patch's shape cannot change. */
  readonly quorum: { readonly size: number; readonly onStep: (by: 1 | -1) => void } | null
  /** Opens the group's summary on hover and focus. */
  readonly summaryTrigger: SummaryTriggerProps
}

export function GroupStrip(props: GroupStripProps) {
  const { group, card, look, jacks, keeperCards, goalTitleById, saving, quorum } = props
  const { key, title, duty } = card
  const openMember = group.members.find((m) => memberCardKey(group.id, m.name) === keeperCards.openKey) ?? null

  const hasAnyWired = card.inPorts.some((p) => p.wired) || card.outPorts.some((p) => p.wired)
  const fold = { expanded: look.expanded, keepOne: !hasAnyWired, keepWalkthroughTarget: true }
  const shownIn = foldPorts(card.inPorts, jacks, fold)
  const shownOut = foldPorts(card.outPorts, jacks, fold)
  const steppedQuorum = quorum !== null
    && (look.expanded || shownIn.visible.some((p) => parseInJack(p.jack)?.port.kind === 'group_quorum'))
    ? quorum
    : null

  const seatMoves = props.seats === null ? [] : [...props.seats.joins, ...props.seats.leaves]
  // A group the server read shows its checks once it defines one or a run of it is on record.
  const checkRuns = group.checkRuns
  const showsChecks = checkRuns !== null
    && (group.checks.length > 0 || (checkRuns.kind === 'listing' && checkRuns.runs.length > 0))

  return html`
    <article
      className="pb-strip-card pb-strip-card--bot pb-strip-card--group"
      data-testid=${`pb-mod-group-${group.id}`}
      data-dimmed=${look.dimmed ? 'true' : 'false'}
      data-unused=${look.unused ? 'true' : 'false'}
      data-pulsed=${props.pulsed ? 'true' : 'false'}
      ...${props.summaryTrigger}
    >
      <${JackBay} shelf="bot" module=${title} inPorts=${shownIn.visible} outPorts=${shownOut.visible} jacks=${jacks} />

      <div className="pb-strip-body" data-pb-zone="bot-voice">
        <div className="pb-strip-kicker-row">
          <span className="pb-kicker">그룹</span>
          <div className="pb-strip-head-actions">
            ${foldButton({
              testId: `pb-expand-group-${group.id}`,
              expanded: look.expanded,
              hiddenCount: shownIn.hiddenCount + shownOut.hiddenCount,
              onToggle: look.onToggle,
            })}
            ${props.seats !== null && seatMoves.length > 0 && html`
              <select
                className="pb-select pb-member-move"
                data-testid=${`pb-group-keepers-${group.id}`}
                aria-label=${`${title} 그룹에 Keeper 넣기·빼기`}
                value=""
                disabled=${saving}
                onChange=${(e: SyntheticEvent<HTMLSelectElement>) => {
                  const move = seatMoves.find((m) => m.key === e.currentTarget.value)
                  if (move !== undefined && move.blocked === null) props.onMoveKeeper(move.keeperName, move.groupId)
                }}
              >
                <option value="">Keeper 넣기·빼기</option>
                ${props.seats.joins.length > 0 && html`
                  <optgroup label="이 그룹에 넣기">
                    ${props.seats.joins.map((m) => html`
                      <option key=${m.key} value=${m.key} disabled=${m.blocked !== null}>${m.label}</option>
                    `)}
                  </optgroup>
                `}
                ${props.seats.leaves.length > 0 && html`
                  <optgroup label="이 그룹에서 빼기">
                    ${props.seats.leaves.map((m) => html`<option key=${m.key} value=${m.key}>${m.label}</option>`)}
                  </optgroup>
                `}
              </select>
            `}
            ${props.onDelete !== null && html`
              <button
                type="button"
                className="pb-icon-x"
                disabled=${saving}
                aria-label=${`${title} 그룹 삭제`}
                title="그룹 삭제"
                onClick=${props.onDelete}
              >
                ×
              </button>
            `}
          </div>
        </div>

        <h2 className="pb-strip-title" title=${title}>${title}</h2>
        ${duty && html`
          <p className="pb-strip-sub pb-role-sub" title=${group.instructions || duty}>${duty}</p>
        `}

        <div className="pb-member-list" aria-label=${`${title} 구성원`}>
          ${group.members.length === 0
            ? html`<span className="pb-empty-note">배정된 Keeper 없음</span>`
            : group.members.map((member) => {
                const memberKey = memberCardKey(group.id, member.name)
                const note = qualificationNote(props.qualificationOf(group.requiredIdentities, member.name))
                const noteId = `${keeperCards.cardId}-qualification-${memberKey}`
                const chip = keeperChip(keeperCards, {
                  name: member.name,
                  cardKey: memberKey,
                  testId: `pb-member-${memberKey}`,
                  turn: member.status,
                  describedBy: note === null ? null : noteId,
                })
                // The note stays beside its own chip when the list wraps, so it is never read as the next one's.
                return note === null
                  ? chip
                  : html`
                    <span key=${member.name} className="pb-member-with-note">
                      ${chip}
                      <span
                        id=${noteId}
                        className="pb-member-qualification"
                        data-testid=${`pb-member-qualification-${memberKey}`}
                      >${note}</span>
                    </span>
                  `
              })}
        </div>

        ${openMember !== null && openKeeperCard(keeperCards, {
          name: openMember.name, turn: openMember.status, inboundTo: 'group', moduleKey: key,
        })}

        ${showsChecks && html`
          <${PatchbayGroupChecks}
            groupTitle=${title}
            checks=${group.checks}
            runs=${checkRuns}
            nowSec=${props.nowSec}
            cancel=${props.cancelCheckRun}
          />
        `}

        ${(group.goals.length > 0 || steppedQuorum !== null) && html`
          <div className="pb-strip-foot">
            ${group.goals.map((gid) => html`
              <button
                key=${gid}
                type="button"
                className="pb-goal-option"
                aria-pressed=${props.focusedGoalId === gid}
                title=${goalTitleById.get(gid) ?? gid}
                onClick=${() => props.onToggleGoal(gid)}
              >
                ${goalTitleById.get(gid) ?? gid}
              </button>
            `)}
            ${steppedQuorum !== null && html`
              <span className="pb-quorum-ctrl">
                <span>합동 ${steppedQuorum.size}명</span>
                <button
                  type="button"
                  className="pb-step-btn"
                  aria-label=${`${title} 합동 인원 줄이기`}
                  disabled=${steppedQuorum.size <= 1}
                  onClick=${() => steppedQuorum.onStep(-1)}
                >−</button>
                <button
                  type="button"
                  className="pb-step-btn"
                  aria-label=${`${title} 합동 인원 늘리기`}
                  onClick=${() => steppedQuorum.onStep(1)}
                >+</button>
              </span>
            `}
          </div>
        `}
      </div>
    </article>
  `
}

/** The channel jacks of the Keepers, by what the reader may wire. */
export type ChannelWiring = 'none' | 'owner' | 'operator'

export interface KeepersStripProps {
  readonly look: StripLook
  readonly jacks: RackJacks
  readonly viewing: boolean
  readonly cables: readonly PatchbayCable[]
  readonly groups: readonly PatchbayGroup[]
  readonly keepers: readonly ShelfKeeper[]
  /** Every Keeper the patch could call, the ones the shelf leaves out too. */
  readonly directKeepers: readonly ShelfKeeper[]
  readonly channelWiring: ChannelWiring
  readonly keeperCards: KeeperCards
  readonly titleRef: Ref<HTMLHeadingElement>
  readonly approval?: { readonly keepers: ReadonlySet<string>; readonly open: () => void }
}

export function keeperBayPorts(keepers: readonly ShelfKeeper[], groups: readonly PatchbayGroup[],
  cables: readonly PatchbayCable[], wired: RackJacks['wired'], channelWiring: ChannelWiring) {
  const inPorts = keepers.flatMap((k) => {
    const key = keeperKey(k.name)
    const inbox = bayInPort(wired, key, 'inbox', k.name, 'orange')
    const keeperIn = (port: 'connector_turn' | 'connector_reply' | 'tool_run') =>
      ({ ...bayInPort(wired, key, port, shortPortLabel(port), 'orange'), owner: k.name })
    const inputs = [keeperIn('connector_turn'), keeperIn('connector_reply')]
    const run = keeperIn('tool_run')
    return [
      inbox,
      ...inputs.filter((input) => channelWiring !== 'none' || input.wired),
      ...(channelWiring === 'operator' || run.wired ? [run] : []),
    ]
  })
  const startsChecks = new Set(groups.filter((g) => g.checks.length > 0).flatMap((g) => g.members.map((m) => m.name)))
  const outPorts = keepers.flatMap((k): readonly BayPort[] => {
    const key = keeperKey(k.name)
    const offered = [
      ...KEEPER_DEFAULT_OUT_PORTS,
      ...(startsChecks.has(k.name) ? CHECK_OUT_PORTS : []),
      ...(channelWiring !== 'none' ? CONNECTOR_OUT_PORTS : []),
      ...(channelWiring === 'operator' ? OPERATOR_OUT_PORTS : []),
    ]
    return mergeUnique(offered, wiredOutPortsFor(key, cables))
      .map((port) => ({ ...bayOutPort(wired, key, port, shortPortLabel(port), 'orange'), owner: k.name }))
  })
  return { inPorts, outPorts }
}

export function KeepersStrip(props: KeepersStripProps) {
  const { look, jacks, cables, groups, keepers, directKeepers, channelWiring, keeperCards } = props
  // The Keepers this patch calls by name get a chip with what they do now; the rest are only jacks to plug into.
  const wiredKeepers = keepers.filter((k) => k.wired)
  const openKeeper = wiredKeepers.find((k) => directCardKey(k.name) === keeperCards.openKey)
  // The patchbay's read of each member's model turn. A Keeper in no group has none.
  const turnByName = new Map(groups.flatMap((g) => g.members.map((m) => [m.name, m.status] as const)))
  const { inPorts, outPorts } = keeperBayPorts(keepers, groups, cables, jacks.wired, channelWiring)
  // Every Keeper's 받은함 is a place a cable can go, so none is folded away.
  const shownOut = foldPorts(outPorts, jacks, { expanded: look.expanded, keepOne: false, keepWalkthroughTarget: false })
  return html`
    <article
      className="pb-strip-card pb-strip-card--bot pb-strip-card--keepers"
      data-testid="pb-mod-keepers"
      data-dimmed=${look.dimmed ? 'true' : 'false'}
      data-unused=${look.unused ? 'true' : 'false'}
    >
      <${JackBay} shelf="bot" module=${KEEPERS_CARD_TITLE} inPorts=${inPorts} outPorts=${shownOut.visible} jacks=${jacks} />
      <div className="pb-strip-body" data-pb-zone="bot-voice">
        <div className="pb-strip-kicker-row">
          <span className="pb-kicker">개인 Keeper</span>
          ${foldButton({
            testId: 'pb-expand-keepers', expanded: look.expanded, hiddenCount: shownOut.hiddenCount, onToggle: look.onToggle,
          })}
        </div>
        <h2 ref=${props.titleRef} className="pb-strip-title" tabIndex=${-1}>${KEEPERS_CARD_TITLE}</h2>
        <p className="pb-strip-sub">${props.viewing ? `이 패치가 부르는 ${directKeepers.filter((k) => k.wired).length}명` : `${directKeepers.length}명 등록`}</p>
        ${props.approval && keepers.some(({ name }) => props.approval?.keepers.has(name)) && html`
          <button type="button" className="pb-btn pb-btn--sm pb-shared-approval-jump"
            onClick=${props.approval.open}>도구 승인 경로</button>
        `}
        ${wiredKeepers.length > 0 && html`
          <div className="pb-member-list" aria-label="이 패치가 부르는 개인 Keeper">
            ${wiredKeepers.map((k) => keeperChip(keeperCards, {
              name: k.name,
              cardKey: directCardKey(k.name),
              testId: `pb-direct-keeper-${k.name}`,
              turn: turnByName.get(k.name) ?? null,
              describedBy: null,
            }))}
          </div>
        `}
        ${openKeeper !== undefined && openKeeperCard(keeperCards, {
          name: openKeeper.name,
          turn: turnByName.get(openKeeper.name) ?? null,
          inboundTo: 'keeper',
          moduleKey: keeperKey(openKeeper.name),
        })}
      </div>
    </article>
  `
}
