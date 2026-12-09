/**
 * The card under a group's member list that says what one Keeper is doing now, the situation the list gives
 * for it, and where it runs. The words are the Lanes list's own for that Keeper (`SpotlightActor`), so the rack
 * and the list never say two things about the same Keeper. The situation line is the list's `whyText`: it can
 * be the reasons the turn started, the tail of the Keeper's output, a waiting reason, a directive or the last
 * failure, so the card does not call it "what woke the Keeper". The card also lists the cables of the open
 * patch that end at the Keeper's group, each with how it wakes and when it last passed a signal. Another patch
 * may use the same group; the card names only the patch on the rack.
 *
 * Nothing here is guessed. A Keeper the list holds no row for is said to be absent from the list, which is not
 * the same as idle; a list that is not read whole says it cannot tell; an example member says it is not a
 * real Keeper.
 */

import { html } from '../../lib/html'
import type { SpotlightActor } from './lanes-model'
import type { PatchbayMemberStatus, PatchbayWakeMode } from './patchbay-model'

/** The parts of a Lanes list row the card shows. */
export type KeeperNow = Pick<
  SpotlightActor,
  'name' | 'laneId' | 'laneTitle' | 'statusLabel' | 'tone' | 'whatText' | 'whyText' | 'whereText'
>

/** Rows by Keeper name, most urgent first (the order of the list). A Keeper in two lanes has two rows. */
export type KeeperNowIndex = ReadonlyMap<string, readonly KeeperNow[]>

export function keeperNowIndex(actors: readonly SpotlightActor[]): KeeperNowIndex {
  const byName = new Map<string, KeeperNow[]>()
  for (const actor of actors) {
    const row: KeeperNow = {
      name: actor.name,
      laneId: actor.laneId,
      laneTitle: actor.laneTitle,
      statusLabel: actor.statusLabel,
      tone: actor.tone,
      whatText: actor.whatText,
      whyText: actor.whyText,
      whereText: actor.whereText,
    }
    const rows = byName.get(actor.name)
    if (rows === undefined) byName.set(actor.name, [row])
    else rows.push(row)
  }
  return byName
}

export type KeeperCardFacts =
  | { readonly kind: 'template' }
  | { readonly kind: 'unread' }
  | { readonly kind: 'quiet' }
  | { readonly kind: 'rows'; readonly rows: readonly KeeperNow[] }

/**
 * What the card can say about one member. `index` is null while the Lanes list has not been read whole; an
 * example member is not a Keeper whatever the list holds.
 */
export function keeperCardFacts(
  name: string,
  isTemplate: boolean,
  index: KeeperNowIndex | null | undefined,
): KeeperCardFacts {
  if (isTemplate) return { kind: 'template' }
  if (index === null || index === undefined) return { kind: 'unread' }
  const rows = index.get(name)
  return rows === undefined ? { kind: 'quiet' } : { kind: 'rows', rows }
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
 * The words for the chip's own status. The server calls a member BUSY while a model turn is running or waiting
 * for inference, which is not the same as having work on the list: a Keeper with a claimed task and no turn
 * running reads 대기 중 on the chip and 작업 진행 in the list row, and the card shows both so they do not look
 * like a contradiction. A status added to the type is a compile error here.
 */
export function turnText(status: PatchbayMemberStatus): string {
  switch (status) {
    case 'BUSY':
      return '턴이 진행 중이에요'
    case 'IDLE':
      return '진행 중인 턴이 없어요'
  }
}

/** A cable that ends at the group, in words, with how it wakes the Keepers and when it last passed a signal. */
export interface InboundCableLine {
  readonly id: string
  readonly flowText: string
  /** How a signal on this cable reaches the Keeper: "즉시 깨움", "주기마다 모아서" or "다음 턴에 동봉". */
  readonly wakeText: string
  /** Null when the cable has never passed a signal. */
  readonly activityText: string | null
}

/** The cables of the patch on the rack that end at the group, or why there is no such list. */
export type InboundCables =
  | { readonly kind: 'no_patch' }
  | { readonly kind: 'patch'; readonly enabled: boolean; readonly lines: readonly InboundCableLine[] }

export interface KeeperNowCardProps {
  readonly name: string
  readonly facts: KeeperCardFacts
  /** The status the chip shows; not shown for an example member, whose status is not a Keeper's. */
  readonly turn: PatchbayMemberStatus
  readonly inbound: InboundCables
  readonly onOpenLane?: (laneId: string) => void
  readonly onClose: () => void
}

export const KEEPER_CARD_TEXT = {
  template: '예시 구성원이에요. 실제 Keeper 가 아니라서 지금 하는 일이 없어요.',
  unread: 'Lanes 목록을 아직 다 읽지 못해서 지금 하는 일을 알 수 없어요.',
  quiet: 'Lanes 목록에 이 Keeper 의 진행 중인 일이 올라와 있지 않아요.',
  noContext: '목록에 적힌 상황이 없어요',
  noPatch: '열린 패치가 없어서 신호선을 보여 줄 수 없어요',
  noInbound: '이 패치에는 이 그룹으로 들어오는 신호선이 없어요',
  patchOff: '이 패치는 꺼져 있어서 신호가 지나가지 않아요',
  neverPassed: '아직 신호가 지나가지 않았어요',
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

      ${facts.kind !== 'template' && html`
        <dl className="pb-keeper-card-row" data-testid=${`pb-keeper-card-turn-${name}`}>
          <dt>모델 턴</dt>
          <dd>${turnText(props.turn)}</dd>
        </dl>
      `}
      ${facts.kind === 'template' && html`<p className="pb-keeper-card-note">${KEEPER_CARD_TEXT.template}</p>`}
      ${facts.kind === 'unread' && html`<p className="pb-keeper-card-note">${KEEPER_CARD_TEXT.unread}</p>`}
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
        <span className="pb-keeper-card-label">이 패치에서 이 그룹으로 들어오는 신호선</span>
        ${inbound.kind === 'no_patch' && html`<span className="pb-keeper-card-note">${KEEPER_CARD_TEXT.noPatch}</span>`}
        ${inbound.kind === 'patch' && !inbound.enabled && html`<span className="pb-keeper-card-note">${KEEPER_CARD_TEXT.patchOff}</span>`}
        ${inbound.kind === 'patch' && inbound.lines.length === 0 && html`
          <span className="pb-keeper-card-note">${KEEPER_CARD_TEXT.noInbound}</span>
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
