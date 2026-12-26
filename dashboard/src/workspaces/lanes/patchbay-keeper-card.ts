/**
 * The card under a Keeper's chip that says what one Keeper is doing now, the situation the list gives
 * for it, and where it runs. The words are the Lanes list's own for that Keeper (`SpotlightActor`), so the rack
 * and the list never say two things about the same Keeper. The situation line is the list's `whyText` with its
 * `faultText` after it: it can be the reasons the turn started, the tail of the Keeper's output, a waiting
 * reason, a directive or the last failure, so the card does not call it "what woke the Keeper". The list marks
 * a current blocker with `!`; this card spells the failure out. The card also lists the cables of the open
 * patch that end at the Keeper's group, or at the Keeper itself when it is in no group, each with how it wakes
 * and when it last passed a signal. Another patch may use the same group; the card names only the patch on the rack.
 *
 * Nothing here is guessed. The list shows a card for every Keeper whose turn runs or that holds work, so a
 * Keeper whose turn it read and that has no card runs no turn and has no work on the list. The server reads a Keeper's turn only for a
 * viewer who may read that Keeper, so the Keeper listing can hold Keepers whose turn the list never sees; for
 * those, and while the list is not read whole, the card says it cannot tell. Only for those two does the card
 * show the patchbay's own read of a member's model turn: the list is read again on every turn change, while the
 * patchbay is read again only when it changes.
 */

import { useLayoutEffect, useRef, type KeyboardEvent } from 'react'
import { html } from '../../lib/html'
import { isDismissEscape, preventRepeatedEnter } from '../../lib/keyboard'
import type { SpotlightActor } from './lanes-model'
import type { PatchbayMemberStatus, PatchbayWakeMode } from '../../patchbay/patchbay-model'

/** The parts of a Lanes list Keeper card the rack's card shows. */
export type KeeperNow = Pick<
  SpotlightActor,
  'name' | 'statusKind' | 'statusLabel' | 'tone' | 'startedAtMs' | 'whatText' | 'whyText' | 'whereText'
>

/** The list's card of every Keeper that has one, and null for every other Keeper whose turn the list read. A
 *  Keeper whose turn was not read is not a key unless the list has a card for it. */
export type KeeperNowIndex = ReadonlyMap<string, KeeperNow | null>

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
  const byName = new Map<string, KeeperNow | null>()
  for (const name of listed) byName.set(name, null)
  for (const actor of actors) {
    byName.set(actor.name, {
      name: actor.name,
      statusKind: actor.statusKind,
      statusLabel: actor.statusLabel,
      tone: actor.tone,
      startedAtMs: actor.startedAtMs,
      whatText: actor.whatText,
      whyText: joinSituation(actor.whyText, actor.faultText),
      whereText: actor.whereText,
    })
  }
  return byName
}

export type KeeperCardFacts =
  /** The list, or the Keepers' turns, is not read whole. */
  | { readonly kind: 'unread' }
  /** The list is read whole and did not read the Keeper's turn. */
  | { readonly kind: 'untold' }
  /** The list read the Keeper's turn and has no card for it: no turn runs and it holds no work. */
  | { readonly kind: 'quiet' }
  | { readonly kind: 'row'; readonly row: KeeperNow }

/**
 * What the card can say about one member. `index` is null while the Lanes list has not been read whole.
 */
export function keeperCardFacts(
  name: string,
  index: KeeperNowIndex | null | undefined,
): KeeperCardFacts {
  if (index === null || index === undefined) return { kind: 'unread' }
  const row = index.get(name)
  if (row === undefined) return { kind: 'untold' }
  return row === null ? { kind: 'quiet' } : { kind: 'row', row }
}

/** Whether the list says if the Keeper's turn runs. When it does not, the patchbay's read of a member is shown. */
export function listTellsTurn(facts: KeeperCardFacts): boolean {
  switch (facts.kind) {
    case 'row':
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
    case 'STEER':
      return '진행 중인 턴에 알림'
    case 'NOW':
      return '즉시 깨움'
    case 'AT_TICK':
      return '주기마다 모아서'
    case 'CARRY':
      return '다음 턴에 동봉'
  }
}

/**
 * The words for the patchbay's read of a member. The rack can retain an older status. The server calls a member
 * BUSY while a turn runs, waits for inference, or a received event waits in its queue, and STOPPED while a wake
 * cannot reach the Keeper (not registered, paused, or not running), so what is sent to it waits in the queue. A
 * status added to the type is a compile error here.
 */
export function patchbayMemberLabel(status: PatchbayMemberStatus): string {
  switch (status) {
    case 'BUSY':
      return 'Patchbay 표시 · 처리 중'
    case 'IDLE':
      return 'Patchbay 표시 · 대기 중'
    case 'STOPPED':
      return 'Patchbay 표시 · 멈춤'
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
  readonly id: string
  readonly name: string
  readonly facts: KeeperCardFacts
  /** The patchbay's read of the model turn, for a group member; null for a Keeper in no group. */
  readonly turn: PatchbayMemberStatus | null
  /** Where the cables in `inbound` end: the Keeper's group, or the Keeper itself. */
  readonly inboundTo: 'group' | 'keeper'
  readonly inbound: InboundCables
  readonly onClose: () => void
}

export const KEEPER_CARD_TEXT = {
  unread: 'Lanes 목록을 다 읽지 못했습니다.',
  untold: 'Lanes에서 현재 턴을 확인할 수 없습니다.',
  quiet: '진행 중인 턴이나 작업이 없습니다.',
  noContext: '기록 없음',
  noPatch: '열린 패치가 없습니다.',
  noInbound: '이 패치에서 받는 신호가 없습니다.',
  inboundGroup: '그룹으로 들어오는 신호',
  inboundKeeper: 'Keeper로 들어오는 신호',
  patchOff: '패치가 꺼져 있어 신호를 전달하지 않습니다.',
  neverPassed: '통과 이력 없음',
} as const

export function KeeperNowCard(props: KeeperNowCardProps) {
  const { name, facts, inbound, id } = props
  const panel = useRef<HTMLDivElement>(null)
  const opener = useRef<HTMLButtonElement | null>(null)
  const closeButton = useRef<HTMLButtonElement>(null)
  const close = () => {
    const trigger = opener.current
    props.onClose()
    if (!trigger?.isConnected) return
    // Native focus can leave a partly visible button behind the stage edge.
    trigger.focus({ preventScroll: true })
    trigger.scrollIntoView?.({ block: 'nearest', inline: 'nearest' })
  }
  useLayoutEffect(() => {
    const card = panel.current
    const rack = card?.closest('.pb-root')
    if (!card || !rack) return
    // A stage can offer both a group chip and a title for the same Keeper.
    const controls = rack.querySelectorAll<HTMLButtonElement>(`button[aria-controls="${id}"]`)
    const active = Array.from(controls).find(button => button === card.ownerDocument.activeElement)
    opener.current = active ?? controls[0] ?? null
    // Switching rack views can remount a card. Only an explicit open moves the view.
    if (!active) return
    card.scrollIntoView?.({ block: 'nearest', inline: 'nearest' })
    // A separate stage can scroll the button out of sight. Keep the keyboard
    // with the details in that case, and on the trigger for an inline card.
    const rect = active.getBoundingClientRect()
    if (rect.width && !active.contains(card.ownerDocument.elementFromPoint(
      rect.left + rect.width / 2, rect.top + rect.height / 2,
    ))) closeButton.current?.focus()
  }, [name, id])
  return html`
    <div
      id=${id}
      ref=${panel}
      className="pb-keeper-card"
      role="group"
      aria-label=${`${name} 상태`}
      data-testid=${`pb-keeper-card-${name}`}
      onKeyDown=${(e: KeyboardEvent<HTMLDivElement>) => {
        if (!isDismissEscape(e)) return
        e.preventDefault()
        e.stopPropagation()
        if (!e.repeat) close()
      }}
      onClick=${(e: { stopPropagation: () => void }) => e.stopPropagation()}
    >
      <div className="pb-keeper-card-head">
        <strong className="pb-keeper-card-name">${name}</strong>
        <button
          type="button"
          className="pb-icon-x"
          aria-label=${`${name} 상태 닫기`}
          ref=${closeButton}
          onKeyDown=${preventRepeatedEnter}
          onClick=${close}
        >
          ×
        </button>
      </div>

      ${!listTellsTurn(facts) && props.turn !== null && html`
        <p className="pb-keeper-card-note" data-testid=${`pb-keeper-card-turn-${name}`}>
          ${patchbayMemberLabel(props.turn)}
        </p>
      `}
      ${facts.kind === 'unread' && html`<p className="pb-keeper-card-note">${KEEPER_CARD_TEXT.unread}</p>`}
      ${facts.kind === 'untold' && html`<p className="pb-keeper-card-note">${KEEPER_CARD_TEXT.untold}</p>`}
      ${facts.kind === 'quiet' && html`<p className="pb-keeper-card-note">${KEEPER_CARD_TEXT.quiet}</p>`}
      ${facts.kind === 'row' && html`
        <dl className="pb-keeper-card-row" data-tone=${facts.row.tone}>
          <dt>상태</dt>
          <dd><span className="pb-keeper-card-status">${facts.row.statusLabel}</span></dd>
          <dt>지금 하는 일</dt>
          <dd>${facts.row.whatText}</dd>
          <dt>상황</dt>
          <dd>${facts.row.whyText ?? KEEPER_CARD_TEXT.noContext}</dd>
          <dt>어디서</dt>
          <dd>${facts.row.whereText}</dd>
        </dl>
      `}

      <div className="pb-keeper-card-inbound">
        <span className="pb-keeper-card-label">
          ${props.inboundTo === 'group' ? KEEPER_CARD_TEXT.inboundGroup : KEEPER_CARD_TEXT.inboundKeeper}
        </span>
        ${inbound.kind === 'no_patch' && html`<span className="pb-keeper-card-note">${KEEPER_CARD_TEXT.noPatch}</span>`}
        ${inbound.kind === 'patch' && !inbound.enabled && html`<span className="pb-keeper-card-note">${KEEPER_CARD_TEXT.patchOff}</span>`}
        ${inbound.kind === 'patch' && inbound.lines.length === 0 && html`
          <span className="pb-keeper-card-note">
            ${KEEPER_CARD_TEXT.noInbound}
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
