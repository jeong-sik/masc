/**
 * The card under a Keeper's chip that says what one Keeper is doing now, the situation the list gives
 * for it, and where it runs. The words are the Lanes list's own for that Keeper (`SpotlightActor`), so the rack
 * and the list never say two things about the same Keeper. The situation line is the list's `whyText` with its
 * `faultText` after it: it can be the reasons the turn started, the tail of the Keeper's output, a waiting
 * reason, a directive or the last failure, so the card does not call it "what woke the Keeper". The list folds
 * the failure behind its own detail button; this card is already a detail, so it says it. The card also lists the cables of the open
 * patch that end at the Keeper's group, or at the Keeper itself when it is in no group, each with how it wakes
 * and when it last passed a signal. Another patch may use the same group; the card names only the patch on the rack.
 *
 * Nothing here is guessed. The list puts every Keeper whose turn runs in a lane, so a Keeper whose turn it read
 * and that has no row runs no turn and has no work on the list. The server reads a Keeper's turn only for a
 * viewer who may read that Keeper, so the Keeper listing can hold Keepers whose turn the list never sees; for
 * those, and while the list is not read whole, the card says it cannot tell. Only for those two does the card
 * show the patchbay's own read of a member's model turn: the list is read again on every turn change, while the
 * patchbay is read again only when it changes.
 */

import { html } from '../../lib/html'
import type { SpotlightActor } from './lanes-model'
import type { PatchbayMemberStatus, PatchbayWakeMode } from './patchbay-model'

/** The parts of a Lanes list row the card shows. */
export type KeeperNow = Pick<
  SpotlightActor,
  | 'name'
  | 'laneId'
  | 'laneTitle'
  | 'statusKind'
  | 'statusLabel'
  | 'tone'
  | 'startedAtMs'
  | 'whatText'
  | 'whyText'
  | 'whereText'
>

/** Every Keeper whose turn the list read, with its rows most urgent first (the order of the list), and every
 *  other actor the list has rows for. A Keeper whose turn was read and that has no row has an empty list. A
 *  Keeper whose turn was not read is not a key unless the list has rows for it. */
export type KeeperNowIndex = ReadonlyMap<string, readonly KeeperNow[]>

function joinSituation(why: string | null, fault: string | null): string | null {
  if (why === null) return fault
  return fault === null ? why : `${why} · ${fault}`
}

/** The Keepers whose turn the turns read answered. The Keeper listing is the same for every viewer, but the
 *  turns read leaves out, or answers as unavailable, a Keeper the viewer may not read: the list cannot say
 *  whether such a Keeper runs a turn. */
export function turnReadNames(
  listed: readonly string[],
  turns: ReadonlyMap<string, { readonly status: 'ok' | 'unavailable' }>,
): string[] {
  return listed.filter((name) => turns.get(name)?.status === 'ok')
}

export function keeperNowIndex(actors: readonly SpotlightActor[], listed: Iterable<string>): KeeperNowIndex {
  const byName = new Map<string, KeeperNow[]>()
  for (const name of listed) byName.set(name, [])
  for (const actor of actors) {
    const row: KeeperNow = {
      name: actor.name,
      laneId: actor.laneId,
      laneTitle: actor.laneTitle,
      statusKind: actor.statusKind,
      statusLabel: actor.statusLabel,
      tone: actor.tone,
      startedAtMs: actor.startedAtMs,
      whatText: actor.whatText,
      whyText: joinSituation(actor.whyText, actor.faultText),
      whereText: actor.whereText,
    }
    const rows = byName.get(actor.name)
    if (rows === undefined) byName.set(actor.name, [row])
    else rows.push(row)
  }
  return byName
}

export type KeeperCardFacts =
  /** The list, or the Keepers' turns, is not read whole. */
  | { readonly kind: 'unread' }
  /** The list is read whole and did not read the Keeper's turn. */
  | { readonly kind: 'untold' }
  /** The list read the Keeper's turn and has no row for it: no turn runs. */
  | { readonly kind: 'quiet' }
  | { readonly kind: 'rows'; readonly rows: readonly [KeeperNow, ...KeeperNow[]] }

/**
 * What the card can say about one member. `index` is null while the Lanes list has not been read whole.
 */
export function keeperCardFacts(
  name: string,
  index: KeeperNowIndex | null | undefined,
): KeeperCardFacts {
  if (index === null || index === undefined) return { kind: 'unread' }
  const rows = index.get(name)
  if (rows === undefined) return { kind: 'untold' }
  const [lead, ...rest] = rows
  return lead === undefined ? { kind: 'quiet' } : { kind: 'rows', rows: [lead, ...rest] }
}

/** Whether the list says if the Keeper's turn runs. When it does not, the patchbay's read of a member is shown. */
export function listTellsTurn(facts: KeeperCardFacts): boolean {
  switch (facts.kind) {
    case 'rows':
    case 'quiet':
      return true
    case 'unread':
    case 'untold':
      return false
  }
}

/** The words `WAKE_OPTIONS` gives each wake mode; a mode added to the type is a compile error here. */
export function wakeModeText(mode: PatchbayWakeMode): string {
  switch (mode) {
    case 'NOW':
      return '즉시 깨움'
    case 'AT_TICK':
      return '주기마다 모아서'
    case 'CARRY':
      return '다음 턴에 동봉'
  }
}

/**
 * The words for the patchbay's read of a member's model turn. The server calls a member BUSY while the Keeper
 * registry holds a running turn for it. A status added to the type is a compile error here.
 */
export function turnText(status: PatchbayMemberStatus): string {
  switch (status) {
    case 'BUSY':
      return '턴이 진행 중이에요'
    case 'IDLE':
      return '진행 중인 턴이 없어요'
  }
}

/** A cable that ends at the group or the Keeper, in words, with how it wakes the Keepers and when it last passed a signal. */
export interface InboundCableLine {
  readonly id: string
  readonly flowText: string
  /** How a signal on this cable reaches the Keeper: "즉시 깨움", "주기마다 모아서" or "다음 턴에 동봉". */
  readonly wakeText: string
  /** Null when the cable has never passed a signal. */
  readonly activityText: string | null
}

/** The cables of the patch on the rack that end at the group or the Keeper, or why there is no such list. */
export type InboundCables =
  | { readonly kind: 'no_patch' }
  | { readonly kind: 'patch'; readonly enabled: boolean; readonly lines: readonly InboundCableLine[] }

export interface KeeperNowCardProps {
  readonly name: string
  readonly facts: KeeperCardFacts
  /** The patchbay's read of the model turn, for a group member; null for a Keeper in no group. */
  readonly turn: PatchbayMemberStatus | null
  /** Where the cables in `inbound` end: the Keeper's group, or the Keeper itself. */
  readonly inboundTo: 'group' | 'keeper'
  readonly inbound: InboundCables
  readonly onOpenLane?: (laneId: string) => void
  readonly onClose: () => void
}

export const KEEPER_CARD_TEXT = {
  unread: 'Lanes 목록을 아직 다 읽지 못해서 지금 하는 일을 알 수 없어요.',
  untold: '이 Keeper 의 턴을 읽지 못해서 지금 하는 일을 알 수 없어요.',
  quiet: 'Lanes 목록에 이 Keeper 의 일이 올라와 있지 않아요. 진행 중인 턴도 없어요.',
  noContext: '목록에 적힌 상황이 없어요',
  noPatch: '열린 패치가 없어서 신호선을 보여 줄 수 없어요',
  noInboundGroup: '이 패치에는 이 그룹으로 들어오는 신호선이 없어요',
  noInboundKeeper: '이 패치에는 이 Keeper 로 들어오는 신호선이 없어요',
  inboundGroup: '이 패치에서 이 그룹으로 들어오는 신호선',
  inboundKeeper: '이 패치에서 이 Keeper 로 들어오는 신호선',
  patchOff: '이 패치는 꺼져 있어서 신호가 통과하지 않아요',
  neverPassed: '아직 통과한 신호가 없어요',
} as const

export function KeeperNowCard(props: KeeperNowCardProps) {
  const { name, facts, inbound } = props
  return html`
    <div
      className="pb-keeper-card"
      role="group"
      aria-label=${`${name} 상태`}
      data-testid=${`pb-keeper-card-${name}`}
      onClick=${(e: { stopPropagation: () => void }) => e.stopPropagation()}
    >
      <div className="pb-keeper-card-head">
        <strong className="pb-keeper-card-name">${name}</strong>
        <button
          type="button"
          className="pb-icon-x"
          aria-label=${`${name} 상태 닫기`}
          onClick=${props.onClose}
        >
          ×
        </button>
      </div>

      ${!listTellsTurn(facts) && props.turn !== null && html`
        <dl className="pb-keeper-card-row" data-testid=${`pb-keeper-card-turn-${name}`}>
          <dt>모델 턴</dt>
          <dd>${turnText(props.turn)}</dd>
        </dl>
      `}
      ${facts.kind === 'unread' && html`<p className="pb-keeper-card-note">${KEEPER_CARD_TEXT.unread}</p>`}
      ${facts.kind === 'untold' && html`<p className="pb-keeper-card-note">${KEEPER_CARD_TEXT.untold}</p>`}
      ${facts.kind === 'quiet' && html`<p className="pb-keeper-card-note">${KEEPER_CARD_TEXT.quiet}</p>`}
      ${facts.kind === 'rows' && facts.rows.map((row) => html`
        <dl className="pb-keeper-card-row" key=${row.laneId} data-tone=${row.tone}>
          <dt>상태</dt>
          <dd><span className="pb-keeper-card-status">${row.statusLabel}</span> · ${row.laneTitle}</dd>
          <dt>지금 하는 일</dt>
          <dd>${row.whatText}</dd>
          <dt>상황</dt>
          <dd>${row.whyText ?? KEEPER_CARD_TEXT.noContext}</dd>
          <dt>어디서</dt>
          <dd>${row.whereText}</dd>
          ${props.onOpenLane !== undefined && html`
            <dd className="pb-keeper-card-open">
              <button
                type="button"
                className="pb-btn pb-btn--sm"
                data-testid=${`pb-keeper-card-open-${row.laneId}`}
                onClick=${() => props.onOpenLane?.(row.laneId)}
              >
                Lanes 목록에서 보기
              </button>
            </dd>
          `}
        </dl>
      `)}

      <div className="pb-keeper-card-inbound">
        <span className="pb-keeper-card-label">
          ${props.inboundTo === 'group' ? KEEPER_CARD_TEXT.inboundGroup : KEEPER_CARD_TEXT.inboundKeeper}
        </span>
        ${inbound.kind === 'no_patch' && html`<span className="pb-keeper-card-note">${KEEPER_CARD_TEXT.noPatch}</span>`}
        ${inbound.kind === 'patch' && !inbound.enabled && html`<span className="pb-keeper-card-note">${KEEPER_CARD_TEXT.patchOff}</span>`}
        ${inbound.kind === 'patch' && inbound.lines.length === 0 && html`
          <span className="pb-keeper-card-note">
            ${props.inboundTo === 'group' ? KEEPER_CARD_TEXT.noInboundGroup : KEEPER_CARD_TEXT.noInboundKeeper}
          </span>
        `}
        ${inbound.kind === 'patch' && inbound.lines.length > 0 && html`
          <ul>
            ${inbound.lines.map((line) => html`
              <li key=${line.id}>
                <span>${line.flowText}</span>
                <span className="pb-keeper-card-when">
                  ${line.wakeText} · ${line.activityText ?? KEEPER_CARD_TEXT.neverPassed}
                </span>
              </li>
            `)}
          </ul>
        `}
      </div>
    </div>
  `
}
