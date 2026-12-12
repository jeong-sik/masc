import { useEffect, useState } from 'react'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { READ_LATE_AFTER_MS, useStayedTrue } from '../../core/late-read'
import type { Observed } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { readFailureMessage } from '../../lib/read-failure'

export function keeperReadError(read: Observed<unknown>): string | undefined {
  if (read.kind === 'absent' || read.kind === 'unreported') return read.reason || '조회할 수 없습니다.'
  const error = read.kind === 'failed' ? read.error : read.kind === 'value' ? read.refreshError : undefined
  return error && readFailureMessage(error)
}

// A reply or an observer refresh can remove the button before the user presses it.
function returnFocusOnRemoval(notice: HTMLDivElement | null) {
  if (!notice) return
  return () => {
    if (notice.contains(document.activeElement)) {
      notice.closest<HTMLElement>('.kp-roster, .kp-stage')?.focus({ preventScroll: true })
    }
  }
}

// A failed read can immediately start again on an observer update. Keep the
// action through that transition, but give ordinary background reads time.
function useRetryVisible(read: Observed<unknown>, failed: boolean) {
  const pending = read.kind !== 'value' || read.stale
  const late = useStayedTrue(pending, READ_LATE_AFTER_MS)
  const [hadFailure, setHadFailure] = useState(false)
  useEffect(() => {
    if (failed || !pending) setHadFailure(failed)
  }, [failed, pending])
  return failed || late || (pending && hadFailure)
}

export function KeeperRosterNotice({ roster, turns, unavailable, retryRoster, retryTurns }: {
  readonly roster: Observed<unknown>
  readonly turns: Observed<unknown>
  readonly unavailable?: boolean
  readonly retryRoster: () => Promise<unknown>
  readonly retryTurns: () => Promise<unknown>
}) {
  const listError = keeperReadError(roster)
  const turnError = unavailable ? '확인하지 못한 턴이 있습니다.' : keeperReadError(turns)
  const listRetry = useRetryVisible(roster, listError !== undefined)
  const turnsRetry = useRetryVisible(turns, turnError !== undefined)
  if (roster.kind === 'loading' && !listRetry) {
    return html`<div className="kp-empty" role="status">Keeper 목록 불러오는 중…</div>`
  }
  const showTurns = roster.kind === 'value' && turnsRetry
  if (!listRetry && !showTurns) return null
  const notice = (label: string, error: string | undefined, retry: () => Promise<unknown>, retained: boolean) => {
    const message = error === undefined
      ? html`<span className="sr-only">${label} </span>${retained ? '이전 결과입니다.' : '응답을 기다리고 있습니다.'}`
      : retained
        ? `마지막 ${label} · 갱신 실패 · ${error}`
        : html`<span className="sr-only">${label} 조회 실패 · </span>${error}`
    return html`
      <div key=${label} ref=${returnFocusOnRemoval} className="kp-notice kp-read-notice" data-tone=${error === undefined ? 'info' : 'warn'}>
        <span role=${error !== undefined && roster.kind !== 'value' ? 'alert' : 'status'}>${message}</span>
        <${RefreshButton} label=${`${label} 다시 불러오기`} onRefresh=${retry} />
      </div>
    `
  }

  return html`
    <div className="kp-read-notices">
      ${listRetry && notice('목록', listError, retryRoster, roster.kind === 'value')}
      ${showTurns && notice('턴 상태', turnError, retryTurns, turns.kind === 'value' && !unavailable)}
    </div>
  `
}
