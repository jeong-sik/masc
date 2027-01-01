import { authSession, canAccessMemberWorkspace, isEpochCurrent } from '../../core/auth'
import { mutationOutbox } from '../../core/mutation-outbox'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { useLatestRead } from '../../lib/use-request'
import { goalListKey, refreshGoalList } from './goals-tab-reads'

export function goalsToCheck() {
  const entries = mutationOutbox.reconcilingEntries.value
  return new Set(entries.filter(entry => entry.domain === 'goal' && entry.actionKind !== 'goal_create')
    .map(entry => entry.targetId))
}

/** A confirmation may already have left the queue. Keep the reason and
 * the read-only recovery action outside the selected row. */
export function InboxGoalCheck({ epoch }: { epoch: number }) {
  const check = useLatestRead()
  const ids = goalsToCheck()
  if (ids.size === 0) return null
  const answer = resourceCache.observe(goalListKey).value
  const error = answer.kind === 'failed' ? answer.error : answer.kind === 'value' ? answer.refreshError : null
  const read = () => {
    if (check.loading || !isEpochCurrent(epoch) || !canAccessMemberWorkspace(authSession.peek())) return
    void check.run(async () => { await refreshGoalList('manual') })
  }
  return html`
    <div className="wk-notice wk-notice--warn wk-inset" data-testid="inbox-goal-check">
      <span role="status">
        목표 요청 결과 미확인 · ${[...ids].join(', ')}
        ${error ? ` · 목표 목록을 읽지 못했습니다. ${error.message}`
          : ' · 같은 목표와 처리 기록이 확인될 때까지 추가 전송을 보류합니다.'}
      </span>
      <button type="button" className="btn-ghost" disabled=${check.loading} onClick=${read}>
        ${check.loading ? '목표 확인 중…' : '목표 결과 다시 읽기'}
      </button>
    </div>
  `
}
