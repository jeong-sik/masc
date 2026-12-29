/**
 * The Keeper section of `Lanes → 목록`: who runs a turn, is blocked, waits to be started, holds Tasks or has
 * input queued now, one card each (`lanes-model.ts`). The head counts the Keepers that run a turn against all
 * of them, and names the Goals and Add-ons that need a look only while some do.
 */

import type { MouseEvent as ReactMouseEvent } from 'react'
import { KeeperBadge } from '../../components/keeper-badge'
import { html } from '../../lib/html'
import { keeperPath, ROUTE } from '../../routes/paths'
import { ShellIcon } from '../../shell/icons'
import { KeeperTurnElapsed, type KeeperTurnsObservation } from '../keepers/turn-elapsed'
import { runningCount } from '../../lib/keeper-activity'
import type { LanesListSnapshot, SpotlightActor } from './lanes-model'
import { ModuleLamps } from './module-lamps'

/** Cards shown before the rest fold behind `+N명 더 보기`. */
export const KEEPER_CARDS_COLLAPSED_LIMIT = 8

/** Whether a source behind the head's counts is read: `—` stands for a read that failed. */
export type CountRead = 'loading' | 'failed' | 'value'

export interface KeeperSectionProps {
  readonly snapshot: LanesListSnapshot
  readonly rosterRead: CountRead
  readonly turnsRead: CountRead
  /**
   * True when every source that gives a Keeper a card was read now: the roster, the turns with each Keeper's
   * waiting queue, and the Tasks. Only then does a section without cards say nobody works.
   */
  readonly cardsRead: boolean
  /**
   * True until the first read of those sources in this session ended, each answering or one failing: a section
   * without cards then says it is reading.
   */
  readonly cardsReading: boolean
  /** False while the Goals are loading or could not be read: the Goal pill then says nothing. */
  readonly goalsRead: boolean
  /** When the turns were read and whether that read is current, for the elapsed time of a running turn. */
  readonly turnsObservation: KeeperTurnsObservation | null
  /** Whether the cards past the first few are shown. The tab holds it, so a redraw of the board keeps it. */
  readonly showAll: boolean
  readonly onToggleShowAll: () => void
  readonly onNavigate: (path: string) => void
  /** Filtered cards to display; falls back to `snapshot.keepers` when omitted. */
  readonly filteredKeepers?: readonly SpotlightActor[]
  /** True when a non-empty quick filter is narrowing the list (expands past collapsed limit). */
  readonly filterActive?: boolean
  readonly onClearFilter?: () => void
  /** Active `KeyJ`/`KeyK` keyboard navigation key (`keeper:<name>`). */
  readonly activeNavKey?: string | null
}

function countText(read: CountRead, count: number): string {
  switch (read) {
    case 'loading':
      return '…'
    case 'failed':
      return '—'
    case 'value':
      return String(count)
  }
}

export function KeeperSection(props: KeeperSectionProps) {
  const { snapshot, showAll, onNavigate } = props
  const { summary } = snapshot
  const filterActive = props.filterActive === true
  const pool = props.filteredKeepers ?? snapshot.keepers
  const visible = showAll || filterActive ? pool : pool.slice(0, KEEPER_CARDS_COLLAPSED_LIMIT)
  const hidden = pool.length - visible.length
  const addonProblemCount = summary.troubleAddonTitles.length + summary.refusedAddonCount
  const addonProblemText = [
    summary.troubleAddonTitles.length > 0 ? `문제: ${summary.troubleAddonTitles.join(', ')}` : null,
    summary.refusedAddonCount > 0 ? `읽히지 않은 선언 ${summary.refusedAddonCount}건` : null,
  ].filter((part) => part !== null).join(' · ')
  const { runningKeeperCount: running, unreadTurnCount } = summary
  // A count the turns did not answer is unknown, whatever the roster says.
  const runningRead: CountRead =
    props.rosterRead === 'value' ? props.turnsRead : props.rosterRead
  // With some turns unread the count is the least there can be, and none seen says nothing.
  const runningText = runningRead === 'value' ? runningCount(running, unreadTurnCount) : countText(runningRead, running)

  const openKeeperChat = (name: string) => onNavigate(keeperPath(name, 'chat'))

  const handleCardClick = (event: ReactMouseEvent<HTMLElement>, name: string) => {
    if (event.defaultPrevented) return
    if (event.target instanceof Element && event.target.closest('button, a, input, select, textarea, summary, [role="button"]')) {
      return
    }
    const selection = typeof window !== 'undefined' ? window.getSelection?.() : null
    if (selection && selection.type === 'Range' && selection.toString().length > 0) return
    openKeeperChat(name)
  }

  const renderCard = (item: SpotlightActor) => {
    const navKey = `keeper:${item.name}`
    const kbdActive = props.activeNavKey === navKey
    return html`
    <div
      key=${item.name}
      className="ln-spot-card"
      data-testid=${`lanes-spotlight-card-${item.name}`}
      data-tone=${item.tone}
      data-lanes-nav-key=${navKey}
      data-kbd-cursor=${kbdActive ? 'true' : undefined}
      onClick=${(event: ReactMouseEvent<HTMLElement>) => handleCardClick(event, item.name)}
    >
      <div className="ln-spot-main">
        <span className="ln-spot-head">
          <span className="ln-spot-identity">
            <span className="ln-badge-deco" aria-hidden="true">
              <${KeeperBadge} id=${item.name} size="sm" variant="sigil" title="" beat=${item.statusKind === 'running'} />
            </span>
            <span className="ln-spot-name">${item.name}</span>
          </span>
          <span className="ln-spot-status">
            <${ModuleLamps} activity=${item.activity} />
            ${item.statusKind !== 'running' && html`
              <span className="ln-pill" data-tone=${item.tone}>${item.statusLabel}</span>
            `}
            ${item.startedAtMs !== null && props.turnsObservation !== null && html`
              <${KeeperTurnElapsed}
                startedAt=${item.startedAtMs}
                observedAt=${props.turnsObservation.observedAt}
                live=${!props.turnsObservation.stale}
              />
            `}
          </span>
        </span>
        ${item.group !== null && html`<span className="ln-spot-where" title=${item.group}>${item.group}</span>`}
        <span
          className="ln-spot-what"
          data-tone=${item.tone}
          title=${item.startReasonsText === null ? undefined : `시작 이유: ${item.startReasonsText}`}
        >${item.whatText}</span>
        ${item.taskSummaryText !== null && html`
          <span className="ln-spot-task mono">${item.taskSummaryText}</span>
        `}
        ${item.lastWordsText !== null && html`<span className="ln-tail"><span>${item.lastWordsText}</span></span>`}
        ${item.noteText !== null && html`<span className="ln-spot-note">${item.noteText}</span>`}
      </div>

      <div className="ln-spot-foot">
        ${item.faultState === 'active_fault' && item.faultText !== null && html`
          <button
            type="button"
            className="ln-fault-mark"
            data-testid=${`lanes-spotlight-fault-${item.name}`}
            title=${item.faultText}
            aria-label=${`${item.name} 문제: ${item.faultText}. Observability에서 보기`}
            onClick=${() => onNavigate(ROUTE.pulse)}
          >!</button>
        `}
        <button
          type="button"
          className="btn-ghost ln-wake-btn ln-icon-btn"
          title="대화"
          aria-label=${`${item.name} 대화`}
          onClick=${() => openKeeperChat(item.name)}
        >
          <${ShellIcon} name="chat" size=${14} />
        </button>
      </div>
    </div>
  `
  }

  return html`
    <section className="ln-spotlight" data-testid="lanes-live-spotlight" aria-label="Keeper 현황">
      <header className="ln-spotlight-head">
        <div className="ln-spotlight-title-wrap">
          <h2 className="ln-spotlight-title">Keeper</h2>
          <span
            className="ln-pill tnum"
            data-testid="lanes-keeper-count"
            data-tone=${runningRead === 'value' && running > 0 ? 'info' : undefined}
          >
            실행 ${runningText} / 전체 ${countText(props.rosterRead, summary.keeperCount)}
          </span>
          ${props.goalsRead && summary.attentionGoalCount > 0 && html`
            <button
              type="button"
              className="ln-pill ln-pill--interactive tnum"
              data-tone="warn"
              data-testid="lanes-goal-attention"
              title="검증 중이거나, 확인을 기다리거나, 막힌 Goal"
              onClick=${() => onNavigate(ROUTE.workGoals)}
            >
              확인할 Goal ${summary.attentionGoalCount}
            </button>
          `}
          ${addonProblemCount > 0 && html`
            <button
              type="button"
              className="ln-pill ln-pill--interactive tnum"
              data-tone="bad"
              data-testid="lanes-addon-problems"
              title=${addonProblemText}
              onClick=${() => onNavigate(ROUTE.lanesAddons)}
            >
              Add-on 문제 ${addonProblemCount}
            </button>
          `}
        </div>
        ${!filterActive && (hidden > 0 || (showAll && pool.length > KEEPER_CARDS_COLLAPSED_LIMIT)) && html`
          <button
            type="button"
            className=${`btn-ghost ln-wake-btn${showAll ? '' : ' tnum'}`}
            data-testid="lanes-spotlight-toggle"
            aria-expanded=${showAll}
            aria-label=${showAll ? 'Keeper 카드 접기' : `Keeper 카드 +${hidden}명 더 보기`}
            onClick=${props.onToggleShowAll}
          >
            ${showAll ? '접기' : `+${hidden}명 더 보기`}
          </button>
        `}
      </header>
      ${visible.length > 0
        ? html`<div className="ln-spotlight-grid">${visible.map(renderCard)}</div>`
        : filterActive && snapshot.keepers.length > 0
          ? html`
              <p className="ap-muted" data-testid="lanes-keepers-no-match">조건에 맞는 Keeper가 없습니다.</p>
              ${props.onClearFilter && html`
                <button
                  type="button"
                  className="btn-ghost"
                  data-testid="lanes-keepers-reset-filter"
                  onClick=${props.onClearFilter}
                >검색어 지우기</button>
              `}
            `
          : props.cardsRead && unreadTurnCount > 0
            ? html`<p className="ap-muted" data-testid="lanes-keepers-unseen">턴이 안 보이는 Keeper가 ${unreadTurnCount}명 있습니다.</p>`
          : props.cardsRead
            ? html`<p className="ap-muted" data-testid="lanes-keepers-quiet">현재 실행 중이거나 작업을 맡은 Keeper가 없습니다.</p>`
            : props.cardsReading && html`<p className="ap-muted" data-testid="lanes-keepers-reading">Keeper를 읽는 중…</p>`}
    </section>
  `
}
