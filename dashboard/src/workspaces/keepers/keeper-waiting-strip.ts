/**
 * The Keeper's waiting inventory under the chat transcript.
 *
 * Rows of one kind (same `source` and `waiting_on`) collapse into one group
 * line with a count, so 123 rows of one kind read as one line instead of
 * 123 cards. The server's step names (`next_action`) stay in a tooltip: they
 * name the server step that consumes the row, not something the operator does.
 */

import { useLayoutEffect, useRef, useState } from 'react'
import { isEpochCurrent, sessionEpoch } from '../../core/auth'
import { pushShellToast } from '../../shell/shell-state'
import { html } from '../../lib/html'
import { nowSecondsSignal, useNowSecondsTicker } from '../../lib/now-signal'
import { formatElapsedCompact, formatWaitingSourceLabel } from './chat-blocks'
import { cancelQueuedEvent } from './keeper-waiting-inventory-api'
import { ROUTE_LIMIT_LABEL } from './turn-context'
import type { KeeperWaitingInventoryData, KeeperWaitingRow, QueuedEvent } from './types'

/** Member lines shown when a group is opened. The rest is counted. */
const GROUP_MEMBER_LIMIT = 50

export interface KeeperWaitingGroup {
  readonly key: string
  readonly source: string
  readonly waitingOn: string
  /** The rows' shared sentence, or null when the rows say different things. */
  readonly sharedWhat: string | null
  readonly rows: readonly KeeperWaitingRow[]
  /** Earliest `since` among the rows, in unix seconds. A reservation whose
   *  time has not come has no `since` (the server sends null), so it adds no
   *  age here, as it adds none to the summary's `oldest_age_seconds`. */
  readonly earliestSince: number | null
  readonly nextActions: readonly string[]
}

/** Groups rows by kind, keeping the server's row order for the first member. */
export function groupWaitingRows(rows: readonly KeeperWaitingRow[]): readonly KeeperWaitingGroup[] {
  const order: string[] = []
  const byKey = new Map<string, KeeperWaitingRow[]>()
  for (const row of rows) {
    const key = `${row.source}\u0000${row.waiting_on}`
    const members = byKey.get(key)
    if (members) {
      members.push(row)
    } else {
      byKey.set(key, [row])
      order.push(key)
    }
  }
  return order.map((key) => {
    const members = byKey.get(key)!
    const first = members[0]!
    const sinceValues = members.flatMap((row) => (row.since === null ? [] : [row.since]))
    return {
      key,
      source: first.source,
      waitingOn: first.waiting_on,
      sharedWhat: members.every((row) => row.what === first.what) && first.what !== '' ? first.what : null,
      rows: members,
      earliestSince: sinceValues.length > 0 ? Math.min(...sinceValues) : null,
      nextActions: [...new Set(members.map((row) => row.next_action).filter((action) => action !== ''))],
    }
  })
}

/** The operator sentence for a group. Rows that say different things show the
 *  first one's sentence and how many more there are; the server's kind name
 *  is the last resort, when no row carries a sentence. */
function groupLabel(group: KeeperWaitingGroup): string {
  if (group.sharedWhat !== null) return group.sharedWhat
  const firstWhat = group.rows.find((row) => row.what !== '')?.what
  return firstWhat ? `${firstWhat} 외 ${group.rows.length - 1}건` : group.waitingOn
}

/** One opened-group line: the row's own sentence when the group's rows say
 *  different things, and the row's blocking reasons (rejection, cancellation,
 *  spent-quota return times). */
export interface KeeperWaitingMember {
  readonly key: string
  readonly label: string | null
  readonly details: readonly string[]
  readonly events: readonly QueuedEvent[]
}

/** The lines an opened group of two or more rows lists, one per row that has
 *  something of its own to say. Rows that share the group's sentence and carry
 *  no reason are only counted, so 123 rows stay one line, while two
 *  rejections of the same kind still show both reasons. */
export function groupMembers(group: KeeperWaitingGroup): readonly KeeperWaitingMember[] {
  if (group.rows.length < 2) return []
  return group.rows.flatMap((row, index) => {
    const label = group.sharedWhat === null ? (row.what || row.waiting_on) : null
    if (label === null && row.detail_lines.length === 0) return []
    return [{ key: `${index}:${row.what}`, label, details: row.detail_lines, events: row.events }]
  })
}

function ageLabel(since: number | null, nowUnix: number): string | null {
  if (since === null) return null
  return `${formatElapsedCompact(Math.max(0, nowUnix - since))} 전부터`
}

/** Shorten standalone raw `kmsg-` hex or UUID message IDs in the 1-line collapsed summary. */
export function compactWaitingPreviewText(text: string): string {
  return text.replace(
    /(?<![A-Za-z0-9_-])(kmsg-[0-9a-f]{8})(?:[0-9a-f]{8,}|(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})(?![A-Za-z0-9_-])/gi,
    '$1…',
  )
}

export function KeeperWaitingStrip(props: {
  readonly inventory: KeeperWaitingInventoryData
  /** Lets the reader take events out of the queue. Left out for one who may not. */
  readonly cancel?: {
    readonly keeperName: string
    readonly isTurnRunning: boolean
    readonly refreshing: boolean
    readonly onDone: () => void
  }
}) {
  const [cancelling, setCancelling] = useState<string | null>(null)
  const [problem, setProblem] = useState<string | null>(null)
  const epoch = sessionEpoch.value
  const flight = useRef<{ interrupted: boolean } | null>(null)
  const target = props.cancel?.keeperName
  useLayoutEffect(() => {
    setProblem(null)
    setCancelling(null)
    return () => { flight.current = null }
  }, [epoch, target])
  useLayoutEffect(() => {
    if (props.cancel?.isTurnRunning && flight.current) flight.current.interrupted = true
  }, [props.cancel?.isTurnRunning])
  useNowSecondsTicker()
  const nowUnix = nowSecondsSignal.value
  const { inventory } = props
  const groups = groupWaitingRows(inventory.rows)
  const total = Math.max(inventory.total_row_count, inventory.rows.length)
  const unlisted = Math.max(0, total - inventory.rows.length)
  // Read failures describe missing evidence, not additional queued work.
  const failed = inventory.rows.filter(row => row.source === 'read_error').length
  const unavailable = inventory.rows.filter(row => row.source === 'observation_unavailable').length
  // A schedule gets its "since" timestamp only when it becomes due.
  const scheduled = inventory.rows.filter(row =>
    row.source === 'schedule_waiting' && row.since === null && row.due_at !== null).length
  const restricted = inventory.rows.filter(row => row.source === 'runtime_quota_spent').length
  const pending = inventory.rows.length - failed - unavailable - scheduled - restricted
  const parts: string[] = []
  if (pending) parts.push(`대기 ${pending}건`)
  if (scheduled) parts.push(`예약 ${scheduled}건`)
  const summary = unlisted ? `목록 ${total}건` : parts.join(' · ')
  const previewGroups = groups.filter(group =>
    group.source !== 'read_error' && group.source !== 'observation_unavailable' && group.source !== 'runtime_quota_spent')
  const preview = previewGroups
    .slice(0, 3)
    .map((group) => compactWaitingPreviewText(
      group.sharedWhat !== null && group.rows.length > 1 ? `${group.sharedWhat} ${group.rows.length}건` : groupLabel(group),
    ))
    .join(' · ')
  const cancelEvents = async (
    { keeperName, onDone }: NonNullable<typeof props.cancel>,
    line: string,
    events: readonly QueuedEvent[],
  ) => {
    if (flight.current || !isEpochCurrent(epoch) || props.cancel?.isTurnRunning || props.cancel?.refreshing) return
    const attempt = { interrupted: false }
    flight.current = attempt
    const current = () => flight.current === attempt && isEpochCurrent(epoch)
    let replayed = 0
    const replays = () => replayed ? ` 이전에 적용된 요청 ${replayed}건을 다시 확인했습니다.` : ''
    const stop = (index: number, reason: string) => {
      const remaining = events.length - index
      const message = reason + (remaining ? ` 나머지 ${remaining}건은 요청하지 않았습니다.` : '') + replays()
      setProblem(message)
      // The last row can vanish as soon as the list is read back.
      pushShellToast(message, 'error')
    }
    setCancelling(line)
    setProblem(null)
    try {
      for (const [index, event] of events.entries()) {
        if (!current()) return
        if (attempt.interrupted) {
          stop(index, '턴이 시작돼 취소를 멈췄습니다.')
          return
        }
        const cancelled = await cancelQueuedEvent(keeperName, event)
        if (!current()) return
        if (!cancelled.ok || cancelled.value === null) {
          const refused = !cancelled.ok && cancelled.error.status !== null
            && cancelled.error.status >= 400 && cancelled.error.status < 500 && cancelled.error.status !== 408
          const why = refused ? '취소하지 못했습니다: ' + cancelled.error.message
            : '취소 결과를 확인하지 못했습니다. 다시 요청하기 전에 대기 목록을 확인하세요.'
          stop(index + 1, (index ? `${index}건 취소 후 ` : '') + why)
          return
        }
        const { status, audited } = cancelled.value
        if (status === 'already_applied') replayed++
        const followedUp = status !== 'committed_followup_failed'
        if (!followedUp || !audited) {
          const missing = [!followedUp && '후속 처리', !audited && '감사 기록'].filter(Boolean).join(' 및 ')
          stop(index + 1, `${index + 1}건의 취소가 적용됐지만 ${missing} 완료를 확인하지 못했습니다.`)
          return
        }
      }
      if (replayed) pushShellToast(replays().trim(), 'info')
    } finally {
      if (current()) {
        onDone()
        flight.current = null
        setCancelling(null)
      }
    }
  }
  /** Takes out every event that a line stands for. */
  const cancelButton = (line: string, name: string, events: readonly QueuedEvent[]) => {
    const { cancel } = props
    if (!cancel || events.length === 0) return null
    const label = events.length > 1 ? `${events.length}건 취소` : '취소'
    return html`
      <button
        type="button"
        className="kp-btn-danger kp-queue-btn kp-waiting-cancel"
        aria-label=${`${name} ${label}`}
        title=${cancel.isTurnRunning ? '턴이 끝난 뒤에 취소할 수 있습니다.' : undefined}
        disabled=${cancel.isTurnRunning || cancelling !== null || cancel.refreshing}
        onClick=${() => void cancelEvents(cancel, line, events)}
      >
        ${cancelling === line ? '취소 중…' : cancel.refreshing ? '목록 확인 중…' : label}
      </button>
    `
  }
  return html`
    <details className="kp-waiting-strip" data-testid="chat-waiting-strip">
      <summary className="kp-activity-group-summary">
        ${failed > 0 && html`<span className="kp-pill" data-tone="bad">조회 오류 ${failed}건</span>`}
        ${unavailable > 0 && html`<span className="kp-pill" data-tone="bad">관측 불가 ${unavailable}건</span>`}
        ${restricted > 0 && html`<span className="kp-pill" data-tone="warn">${ROUTE_LIMIT_LABEL} ${restricted}건</span>`}
        ${summary && html`<span className="kp-pill" data-tone=${pending ? 'warn' : 'idle'}>${summary}</span>`}
        ${total === 0 && html`<span className="kp-pill">대기 목록</span>`}
        ${inventory.oldest_age_seconds !== null && html`
          <span className="kp-pill" title="실제로 기다리는 항목 중 가장 오래된 것의 나이입니다. 시각이 안 된 예약은 세지 않습니다.">
            가장 오래 ${formatElapsedCompact(inventory.oldest_age_seconds)}
          </span>
        `}
        <span className="kp-block-preview">${preview}${previewGroups.length > 3 ? ` 외 ${previewGroups.length - 3}종` : ''}</span>
      </summary>
      <div
        className="kp-waiting-groups"
        data-testid="chat-waiting-groups"
        role="region"
        aria-label="대기 목록"
        tabIndex=${0}
      >
        ${problem !== null && html`<div className="ap-error" role="alert">${problem}</div>`}
        ${groups.map((group) => {
          const age = ageLabel(group.earliestSince, nowUnix)
          const members = groupMembers(group)
          const shown = members.slice(0, GROUP_MEMBER_LIMIT)
          const single = group.rows.length === 1 ? group.rows[0]! : null
          const allEvents = unlisted === 0 && group.rows.every(row => row.events.length > 0)
            ? group.rows.flatMap(row => row.events) : []
          return html`
            <div
              key=${group.key}
              className="kp-waiting-group"
              data-waiting-source=${group.source}
              title=${group.nextActions.length > 0 ? `서버 다음 단계: ${group.nextActions.join(', ')}` : undefined}
            >
              <div className="kp-waiting-group-head">
                ${(group.source !== 'read_error' || !group.sharedWhat) && html`
                  <span className="kp-pill" data-tone="brass">${formatWaitingSourceLabel(group.source)}</span>
                `}
                ${(group.sharedWhat !== null || group.rows.length === 1) && html`<span className="kp-waiting-what">${groupLabel(group)}</span>`}
                ${group.rows.length > 1 && html`<span className="kp-waiting-count">${group.rows.length}건</span>`}
                ${age && html`<span className="kp-waiting-age">${age}</span>`}
                ${cancelButton(group.key, groupLabel(group), allEvents)}
              </div>
              ${single && single.detail_lines.map((line, index) => html`
                <div className="kp-block-status" key=${`detail:${index}`}>${line}</div>
              `)}
              ${members.length > 0 && html`
                <ul className="kp-waiting-members">
                  ${shown.map((member) => html`
                    <li key=${member.key}>
                      ${member.label}
                      ${cancelButton(`${group.key}\u0000${member.key}`, member.label ?? groupLabel(group), member.events)}
                      ${member.details.map((line, index) => html`
                        <div className="kp-block-status" key=${`detail:${index}`}>${line}</div>
                      `)}
                    </li>
                  `)}
                  ${members.length > shown.length && html`<li>+ ${members.length - shown.length}건 더</li>`}
                </ul>
              `}
            </div>
          `
        })}
        ${unlisted > 0 && html`<div className="kp-block-status">+ 목록에 실리지 않은 ${unlisted}건</div>`}
      </div>
    </details>
  `
}
